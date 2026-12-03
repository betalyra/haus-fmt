/**
 * Rule-language spike: the parser (draft v3, "Grammar"). Reads `class`,
 * `fn`, `pattern … [where …]` and `type NAME = [closed] < Case Type… | _ >
 * [by "…" (where Tag(binders): conds… | where tag is PATTERN)… (ok|bad VALUE)…]`.
 * An example's value is kept as its haus text.
 */

import { parseDocument } from "../index.js"

/** Exactly one haus value, with nothing after it but blanks and comments: no separator (`rule ::= … ( ws example )+`). */
function isOneValue(text: string): boolean {
  try {
    const { values, comments } = parseDocument(text)
    if (values.length !== 1) return false
    const blanked = comments.reduce((t, [a, b]) => t.slice(0, a) + " ".repeat(b - a) + t.slice(b), text)
    return blanked.slice(values[0]!.end).trim() === ""
  } catch {
    return false
  }
}

export class RuleError extends Error {
  constructor(readonly code: "schema-syntax" | "rule-invalid" | "rule-too-large" | "rule-example", message: string) {
    super(message)
  }
}

/** `group` / `paren`: how many parentheses directly enclose the node, for the nesting limit (draft v3). */
export type PatAst = (
  | { readonly k: "str"; readonly text: string }
  | { readonly k: "range"; readonly lo: string; readonly hi: string }
  | { readonly k: "ref"; readonly name: string }
  | { readonly k: "seq" | "alt"; readonly items: readonly PatAst[] }
  | { readonly k: "opt"; readonly p: PatAst }
  | { readonly k: "rep"; readonly p: PatAst; readonly min: number; readonly max: number | undefined }
  | { readonly k: "cap"; readonly name: string; readonly p: PatAst; readonly range: readonly [Expr, Expr] | undefined }
) & { readonly group?: number }

export type Expr = (
  | { readonly k: "num"; readonly v: bigint }
  | { readonly k: "str"; readonly v: string }
  | { readonly k: "var"; readonly name: string }
  | { readonly k: "call"; readonly name: string; readonly args: readonly Expr[] }
  | { readonly k: "dflt"; readonly name: string; readonly v: Expr }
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
  | { readonly k: "ins"; readonly a: Expr; readonly set: readonly Expr[] }
  | { readonly k: "is"; readonly name: string; readonly p: PatAst }
) & { readonly paren?: number }

export interface Cond { readonly e: Expr; readonly msg: string | undefined; readonly src: string }
/** What a clause's binder puts in an argument: a name, `_`, or the case of an inner closed variant. */
export type Sub = string | Binder
export interface Binder { readonly tag: string; readonly subs: readonly Sub[] }
export interface Clause { readonly binder: Binder; readonly conds: readonly Cond[] }
/** A variant's shape: its cases with their argument types, and whether it is open. `< >` has no case: any tag. */
export interface Shape {
  readonly closed: boolean
  readonly open: boolean
  readonly cases: ReadonlyMap<string, readonly string[]>
  /** Written in parentheses, `(closed < T String >)`: such a type can't have a rule (draft v3). */
  readonly parenthesized: boolean
}
/** `where tag is PATTERN [otherwise "…"]`: the tags a `< >` type accepts, without payload. */
export interface TagClause { readonly p: PatAst; readonly msg: string | undefined }
export interface Example { readonly ok: boolean; readonly text: string }
/** An item of a class definition: one character, a range, or a class. */
export type ClassItem = { readonly k: "char"; readonly s: string } | { readonly k: "range"; readonly lo: string; readonly hi: string } | { readonly k: "ref"; readonly name: string }
export type Item =
  | { readonly k: "class"; readonly name: string; readonly items: readonly ClassItem[] }
  | { readonly k: "fn"; readonly name: string; readonly params: readonly string[]; readonly body: Expr }
  | { readonly k: "pattern"; readonly name: string; readonly p: PatAst; readonly conds: readonly Cond[] }
  | {
    readonly k: "type"
    readonly name: string
    readonly shape: Shape
    /** Present exactly when the type has a rule: `by`, clauses, examples, in that order. */
    readonly by: string | undefined
    readonly clauses: readonly Clause[]
    readonly tag: TagClause | undefined
    readonly examples: readonly Example[]
  }

/** A token, with where it starts and ends in the source (some tokens may have no blank between them). */
interface Token { readonly t: "id" | "num" | "str" | "op" | "end"; readonly v: string; readonly at: number; readonly end: number }

const OPS = ["..", "??", "==", "!=", "<=", ">=", "(", ")", "{", "}", "[", "]", "<", ">", ",", ":", "|", "?", "*", "=", "+", "-", "."]
const ESCAPES: Record<string, string> = { '"': '"', "\\": "\\", n: "\n", r: "\r", t: "\t" }
/** A haus basic string has no raw control characters (C0, DEL, C1) and no raw bidirectional controls. */
const RAW_FORBIDDEN = /[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/

function lex(src: string): Token[] {
  const out: Token[] = []
  const fail = (at: number, what: string): never => {
    throw new RuleError("schema-syntax", `line ${src.slice(0, at).split("\n").length}: ${what}`)
  }
  const word = (re: RegExp, at: number) => ((re.lastIndex = at), re.exec(src)![0])
  let i = 0
  while (i < src.length) {
    const c = src[i]!
    if (/\s/.test(c)) i++
    else if (src.startsWith("//", i)) while (i < src.length && src[i] !== "\n") i++
    else if (/[A-Za-z_]/.test(c)) {
      const m = word(/[A-Za-z_][A-Za-z0-9_]*/y, i)
      out.push({ t: "id", v: m, at: i, end: i + m.length })
      i += m.length
    } else if (/[0-9]/.test(c)) {
      // An integer as haus writes one: digits with single `_` between them; its value without them.
      const m = word(/[0-9](?:_?[0-9])*/y, i)
      out.push({ t: "num", v: m.replaceAll("_", ""), at: i, end: i + m.length })
      i += m.length
    } else if (c === '"') {
      const at = i++
      let v = ""
      while (src[i] !== '"') {
        if (i >= src.length) fail(at, "unterminated string")
        if (src[i] !== "\\") {
          const ch = String.fromCodePoint(src.codePointAt(i)!)
          if (RAW_FORBIDDEN.test(ch)) fail(i, "a control character in a string: write it as an escape")
          v += ch
          i += ch.length
        } else if (src[i + 1] === "u") {
          const m = /^\\u\{([0-9A-Fa-f]{1,6})\}/.exec(src.slice(i, i + 10)) ?? fail(i, "bad \\u escape")
          const cp = parseInt(m[1]!, 16)
          if (cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) fail(i, "\\u escape is not a scalar value")
          v += String.fromCodePoint(cp)
          i += m[0].length
        } else {
          v += ESCAPES[src[i + 1]!] ?? fail(i, "unknown escape")
          i += 2
        }
      }
      i++
      out.push({ t: "str", v, at, end: i })
    } else {
      // Any other character is a token of its own, an error only where the parser meets it (examples are haus text).
      const op = OPS.find((o) => src.startsWith(o, i)) ?? String.fromCodePoint(src.codePointAt(i)!)
      out.push({ t: "op", v: op, at: i, end: i + op.length })
      i += op.length
    }
  }
  out.push({ t: "end", v: "", at: src.length, end: src.length })
  return out
}

/** The words of the rule language (draft v3): they end a pattern and can't name anything. */
export const WORDS: ReadonlySet<string> = new Set([
  "type", "fn", "pattern", "class", "where", "is", "otherwise", "in", "by", "ok", "bad", "tag",
  "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len",
])
const TOP = new Set(["type", "fn", "pattern", "class"])
/** The built-in classes: they can't name anything either. */
const CLASS_NAMES = new Set(["digit", "upper", "lower", "alpha", "alnum"])
const EXAMPLE_END = new Set(["type", "fn", "pattern", "class", "where", "by", "ok", "bad"])
/**
 * The nesting depth at which parsing stops with `rule-too-large` (draft: "a binding may stop parsing beyond a
 * nesting depth it documents, at least 2000"). A guard for the stack only: the nesting limit (128) is a size check,
 * after inlining (compile.ts). The parser takes at most two frames per level (parentheses, calls, groups,
 * captures, `if`; one for unary `-` and `not`), and so do the passes after it (expr.ts), so 2000 levels fit
 * Node's default stack.
 */
const MAX_NESTING = 2000

/** The grammar's precedence levels, loosest first: `or`, `and`, `not` and a comparison, `+` and `-`, `*`, `div` and `mod`. */
type Level = 0 | 1 | 2 | 3 | 4
const [OR, AND, NOT, SUM, TERM] = [0, 1, 2, 3, 4] as const

export function parse(src: string): Item[] {
  const ts = lex(src)
  let i = 0
  let depth = 0
  const peek = (k = 0) => ts[i + k]!
  const is = (v: string, k = 0) => peek(k).v === v && peek(k).t !== "str"
  const isWord = () => peek().t === "id" && WORDS.has(peek().v)
  const fail = (what: string): never => {
    throw new RuleError("schema-syntax", `line ${src.slice(0, peek().at).split("\n").length}: ${what}, found ${JSON.stringify(peek().v) || "the end"}`)
  }
  const eat = (v: string) => (is(v) ? ts[i++]! : fail(`expected ${v}`))
  const ident = () => (peek().t === "id" ? ts[i++]!.v : fail("expected a name"))
  /** A name being defined or bound: not a word of the language, not `_`. */
  const fresh = () => (isWord() || is("_") || (peek().t === "id" && CLASS_NAMES.has(peek().v)) ? fail("a word of the rule language, a class name or _ can't be a name") : ident())
  /** The names of the file's classes, patterns and functions: one namespace, so no capture or parameter takes one. */
  const defined = new Set(ts.flatMap((t, k) => (t.t === "id" && TOP.has(t.v) && t.v !== "type" && ts[k + 1]?.t === "id" ? [ts[k + 1]!.v] : [])))
  /** A capture's or a parameter's name: as `fresh`, and not a class, pattern or function of the file. */
  const bound = () => (peek().t === "id" && defined.has(peek().v) ? fail("a class, pattern or function name can't name a capture or a parameter") : fresh())
  const string = () => (peek().t === "str" ? ts[i++]!.v : fail("expected a string"))
  /** An integer of the rule language: no leading zero (spec/grammar.ebnf `int`: `007` is not a number). */
  const number = (): string => {
    if (peek().t !== "num") return fail("expected a number")
    if (/^0[0-9_]/.test(src.slice(peek().at, peek().end))) fail("a number has no leading zero")
    return ts[i++]!.v
  }
  const nat = () => Number(number())
  /** The next token follows the last one without a blank. */
  const touching = () => ts[i - 1]!.end === peek().at
  /**
   * One level of nesting: groups, captures, parentheses, call arguments, `not`, unary `-`, `if` (draft v3, Limits).
   * `enter` and `leave` bracket it where the parser recurses level by level (no frame of their own); `nested` elsewhere.
   */
  const enter = (): void => {
    if (++depth > MAX_NESTING) throw new RuleError("rule-too-large", `nesting deeper than ${MAX_NESTING}`)
  }
  const leave = <T>(v: T): T => (depth--, v)
  const nested = <T>(f: () => T): T => (enter(), leave(f()))
  const list = <T>(item: () => T, close: string): T[] => {
    const xs = [item()]
    while (is(",")) { i++; xs.push(item()) }
    eat(close)
    return xs
  }

  // ── patterns ──
  // The parser recurses two frames per level (pattern, pprim): alternatives, sequences and counts are loops.
  const pattern = (): PatAst => {
    const alts: PatAst[] = []
    for (;;) {
      const items: PatAst[] = []
      do items.push(postfix(pprim()))
      while (startsPrim())
      alts.push(items.length === 1 ? items[0]! : { k: "seq", items })
      if (!is("|")) return alts.length === 1 ? alts[0]! : { k: "alt", items: alts }
      i++
    }
  }
  const startsPrim = () => peek().t === "str" || is("(") || is("{") || (peek().t === "id" && !isWord())
  /** `p?`, `p*`, `p*n`, `p*n..m`, `p*n..`: written without blanks. */
  const postfix = (p: PatAst): PatAst => {
    if ((is("?") || is("*")) && !touching()) fail("no blank before ? or *")
    if (is("?")) return i++, { k: "opt", p }
    if (!is("*")) return p
    i++
    if (peek().t !== "num" || !touching()) return { k: "rep", p, min: 0, max: undefined }
    const min = nat()
    if (!is("..") || !touching()) return { k: "rep", p, min, max: min }
    i++
    return { k: "rep", p, min, max: peek().t === "num" && touching() ? nat() : undefined }
  }
  const pprim = (): PatAst => {
    if (peek().t === "str") {
      const lo = string()
      if (!is("..") || !touching()) return { k: "str", text: lo }
      i++
      if (peek().t !== "str" || !touching()) fail('a range is written "a".."f", without blanks')
      return { k: "range", lo, hi: string() }
    }
    if (is("(")) {
      i++
      enter()
      const p = leave(pattern())
      eat(")")
      return { ...p, group: (p.group ?? 0) + 1 }
    }
    if (is("{")) {
      i++
      enter()
      const name = bound()
      eat(":")
      const p = pattern()
      const range = is("in") ? (i++, [operand(SUM), (eat(".."), operand(SUM))] as const) : undefined
      eat("}")
      return leave({ k: "cap", name, p, range })
    }
    if (!startsPrim()) fail("expected a pattern")
    return { k: "ref", name: ident() }
  }

  // ── expressions ──
  // Precedence climbing over the grammar's levels, loosest first: `or` chains of `and` chains of `not` or a
  // comparison, a comparison of sums, sums of terms, terms of unary operands. Each level's operators are a loop;
  // the parser recurses two frames per level of parentheses (unary, operand) and one per unary `-` or `not`.
  const expr = (): Expr => (is("if") ? ifExpr() : operand(OR))
  const ifExpr = (): Expr => {
    i++
    enter()
    const c = expr()
    eat("then")
    const t = expr()
    eat("else")
    return leave({ k: "if", c, t, e: expr() })
  }
  /** An expression of level `min`: a `not` where the level allows one, or a unary operand, and the operators after it. */
  const operand = (min: Level): Expr => {
    if (min <= NOT && is("not")) {
      i++
      enter()
      return climb({ k: "not", a: leave(operand(NOT)) }, AND, min)
    }
    return climb(unary(), TERM, min)
  }
  /** The operators after `first`, an operand of level `from`, through level `min`: each level a flat chain, a comparison one operator. */
  const climb = (first: Expr, from: Level, min: Level): Expr => {
    const at = (level: Level) => from >= level && min <= level
    const t = at(TERM) ? chain(first, ["*", "div", "mod"], unary) : first
    const s = at(SUM) ? chain(t, ["+", "-"], () => operand(TERM)) : t
    const c = at(NOT) ? comparison(s) : s
    const a = at(AND) ? chain(c, ["and"], () => operand(NOT)) : c
    return min <= OR ? chain(a, ["or"], () => operand(AND)) : a
  }
  /** One precedence level: its operands and operators in a flat chain (a single operand stands alone). */
  const chain = (first: Expr, ops: readonly string[], next: () => Expr): Expr => {
    const xs = [first]
    const found: string[] = []
    while (ops.some((o) => is(o))) {
      found.push(ts[i++]!.v)
      xs.push(next())
    }
    return found.length === 0 ? first : { k: "chain", xs, ops: found }
  }
  const comparison = (a: Expr): Expr => {
    if (["==", "!=", "<", "<=", ">", ">="].some((o) => is(o))) return { k: "bin", op: ts[i++]!.v, a, b: operand(SUM) }
    if (!is("in")) return a
    i++
    if (is("{")) return i++, { k: "ins", a, set: list(unary, "}") }
    const lo = operand(SUM)
    eat("..")
    return { k: "inr", a, lo, hi: operand(SUM) }
  }
  const unary = (): Expr => {
    const tk = peek()
    if (is("-")) {
      i++
      enter()
      return { k: "neg", a: leave(unary()) }
    }
    if (tk.t === "num") return { k: "num", v: BigInt(number()) }
    if (tk.t === "str") return i++, { k: "str", v: tk.v }
    if (is("(")) {
      i++
      enter()
      // `expr()`, written out: one frame less per level.
      const e = leave(is("if") ? ifExpr() : operand(OR))
      eat(")")
      return { ...e, paren: (e.paren ?? 0) + 1 }
    }
    // `has` and `len` stand only as calls; any other word of the language or class name is no name here either.
    const builtin = (is("has") || is("len")) && is("(", 1)
    const name = builtin ? ident() : fresh()
    if (is("(")) {
      i++
      if (is(")")) return i++, { k: "call", name, args: [] }
      enter()
      // `list(expr, ")")`, written out: two frames per level of calls (unary, operand), as for parentheses.
      const args = [is("if") ? ifExpr() : operand(OR)]
      while (is(",")) {
        i++
        args.push(is("if") ? ifExpr() : operand(OR))
      }
      eat(")")
      return { k: "call", name, args: leave(args) }
    }
    if (!is("??")) return { k: "var", name }
    i++
    const negative = is("-") ? (i++, true) : false
    const v = peek().t === "num" ? { k: "num" as const, v: BigInt(number()) } : peek().t === "str" && !negative ? { k: "str" as const, v: string() } : fail("?? takes a number or a string")
    return { k: "dflt", name, v: negative ? { k: "neg", a: v } : v }
  }

  // ── conditions, binders, shapes, examples ──
  const cond = (): Cond => {
    const from = peek().at
    const isCond = peek().t === "id" && is("is", 1)
    const e: Expr = isCond ? { k: "is", name: fresh(), p: (i++, pattern()) } : expr()
    const to = peek().at
    const msg = is("otherwise") ? (i++, string()) : undefined
    return { e, msg, src: src.slice(from, to).trim().replace(/\s+/g, " ") }
  }
  /** Conditions separated by commas, a trailing comma allowed. */
  const conds = (): Cond[] => {
    const cs = [cond()]
    while (is(",")) {
      i++
      if (peek().t === "end" || (peek().t === "id" && (TOP.has(peek().v) || is("ok") || is("bad") || is("where")))) break
      cs.push(cond())
    }
    return cs
  }
  const binder = (): Binder => {
    const tag = ident()
    if (!is("(")) return { tag, subs: [] }
    i++
    const sub = (): Sub => (is("_") ? (i++, "_") : peek().t === "id" && is("(", 1) ? binder() : bound())
    return { tag, subs: list(sub, ")") }
  }
  /** `[closed] < Case Type… | _ >`, perhaps in parentheses. */
  const shape = (): Shape => {
    if (is("(")) {
      i++
      const inner = nested(shape)
      eat(")")
      return { ...inner, parenthesized: true }
    }
    const closed = is("closed") ? (i++, true) : false
    const cases = variantCases()
    return { closed, open: !closed, cases, parenthesized: false }
  }
  /** Core `variant_type ::= "<" ws [ "|" ws ] [ alt ( ws "|" ws alt )* ] ws ">"`, each alt a case `tag ( ws atom )*`. */
  const variantCases = (): Map<string, readonly string[]> => {
    eat("<")
    if (is("|")) i++
    const cases = new Map<string, readonly string[]>()
    if (is(">")) return i++, cases
    for (;;) {
      if (peek().t !== "id" || !/^[A-Z][A-Za-z0-9_]*$/.test(peek().v)) fail("expected a case: a tag")
      const name = ident()
      if (cases.has(name)) fail(`the case ${name} twice`)
      const args: string[] = []
      while (startsAtom()) args.push(atom())
      cases.set(name, args)
      if (is(">")) return i++, cases
      eat("|")
    }
  }
  /** Core `atom ::= type_name | param | "(" ws type ws ")" | [ "closed" ws ] record_type | [ "closed" ws ] variant_type`, kept as its text. */
  const startsAtom = () => (peek().t === "id" && !(is("closed") && !(is("{", 1) || is("<", 1)))) || is("(") || is("{") || is("<")
  const atom = (): string => {
    const from = peek().at
    if (is("closed")) i++
    if (is("<")) return nested(variantCases), src.slice(from, ts[i - 1]!.end)
    if (is("{")) return nested(recordType), src.slice(from, ts[i - 1]!.end)
    if (is("(")) {
      i++
      nested(() => {
        // type ::= type_name ( ws atom )+ | atom
        if (peek().t === "id" && /^[A-Z]/.test(peek().v) && !is("closed")) {
          i++
          while (startsAtom()) atom()
        } else atom()
      })
      eat(")")
      return src.slice(from, ts[i - 1]!.end)
    }
    const name = ident()
    if (!/^[A-Z][A-Za-z0-9_]*$/.test(name) && (!/^[a-z][A-Za-z0-9_]*$/.test(name) || ["type", "import", "closed"].includes(name))) fail(`${name} is not a type`)
    return name
  }
  /** A record type, its members read loosely up to the matching brace (the rule language never looks inside). */
  const recordType = (): void => {
    eat("{")
    for (let depth = 1; depth > 0;) {
      if (peek().t === "end") fail("an unclosed record type")
      const t = ts[i++]!
      if (t.t === "op" && t.v === "{") depth++
      if (t.t === "op" && t.v === "}") depth--
    }
  }
  /** `ok VALUE` / `bad VALUE`: the value's haus text, up to the next word that starts a part of the rule. */
  const example = (): Example => {
    const ok = ts[i++]!.v === "ok"
    const from = peek().at
    do i++
    while (peek().t !== "end" && !(peek().t === "id" && EXAMPLE_END.has(peek().v)))
    const text = src.slice(from, peek().at).trim()
    // An example is one haus value: anything else is a syntax error of the schema (draft v3).
    if (!isOneValue(text)) fail(`the example ${JSON.stringify(text)} is not one haus value`)
    return { ok, text }
  }
  const classItem = (): ClassItem => {
    if (peek().t !== "str") return { k: "ref", name: ident() }
    const lo = string()
    if (!is("..") || !touching()) return { k: "char", s: lo }
    i++
    if (peek().t !== "str" || !touching()) fail('a range is written "a".."f", without blanks')
    return { k: "range", lo, hi: string() }
  }

  const item = (): Item => {
    const kw = ident()
    if (kw === "class") {
      const name = fresh()
      eat("=")
      const items = [classItem()]
      while (is("|")) { i++; items.push(classItem()) }
      return { k: "class", name, items }
    }
    if (kw === "fn") {
      const name = fresh()
      eat("(")
      const params = is(")") ? (i++, []) : list(bound, ")")
      eat("=")
      return { k: "fn", name, params, body: expr() }
    }
    if (kw === "pattern") {
      const name = fresh()
      eat("=")
      const p = pattern()
      return { k: "pattern", name, p, conds: is("where") ? (i++, conds()) : [] }
    }
    if (kw !== "type") return fail(`expected class, fn, pattern or type`)
    const name = fresh()
    eat("=")
    const sh = shape()
    if (!is("by")) return { k: "type", name, shape: sh, by: undefined, clauses: [], tag: undefined, examples: [] }
    i++
    const by = string()
    const clauses: Clause[] = []
    let tag: TagClause | undefined
    while (is("where")) {
      i++
      if (is("tag") && is("is", 1)) {
        i += 2
        if (tag !== undefined) fail("a second tag clause")
        const p = pattern()
        tag = { p, msg: is("otherwise") ? (i++, string()) : undefined }
      } else {
        const b = binder()
        eat(":")
        clauses.push({ binder: b, conds: conds() })
      }
    }
    if (!is("ok") && !is("bad")) fail("a rule ends with its examples (ok …, bad …)")
    const examples: Example[] = []
    while (is("ok") || is("bad")) examples.push(example())
    return { k: "type", name, shape: sh, by, clauses, tag, examples }
  }
  const items: Item[] = []
  while (peek().t !== "end") items.push(item())
  return items
}
