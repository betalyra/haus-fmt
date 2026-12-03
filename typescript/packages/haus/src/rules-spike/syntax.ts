/**
 * Rule-language spike: the parser (draft v3, "Grammar"). Reads `chars`,
 * `fn`, `pattern … [where …]` and `type NAME = [closed] < Case Type… | _ >
 * [by "…" (where Tag(binders): conds… | where tag is PATTERN)… (ok|bad VALUE)…]`,
 * and reads and drops `import module (Name, …)` (rules.md §3.3).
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

// ── an explicit stack ────────────────────────────────────────

/**
 * A computation that asks for sub-computations by yielding them (`yield* sub(task)`): `run` keeps them on an
 * explicit stack, so the passes over a rule nest as deep as the rule (2000 levels) on the heap, whatever the
 * host's stack.
 */
export type Task<T> = Generator<Task<unknown>, T, unknown>

/** A sub-computation's result, typed: `const x = yield* sub(task)`. */
export function* sub<T>(task: Task<T>): Generator<Task<unknown>, T, unknown> {
  return (yield task) as T
}

/** Runs a task and the tasks it asks for, depth first, in a loop. */
export function run<T>(task: Task<T>): T {
  const stack: Task<unknown>[] = [task]
  let input: unknown
  for (;;) {
    const step = stack[stack.length - 1]!.next(input)
    if (!step.done) {
      stack.push(step.value)
      input = undefined
      continue
    }
    stack.pop()
    if (stack.length === 0) return step.value as T
    input = step.value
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
/** An item of a `chars` definition: one character, a range, or a character set. */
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
  "type", "fn", "pattern", "chars", "where", "is", "otherwise", "in", "by", "ok", "bad", "tag",
  "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len",
])
const TOP = new Set(["type", "fn", "pattern", "chars"])
/** Not a word, and no name either (rules.md §3.1): it ends a pattern, a named pattern's conditions and an example. */
const IMPORT = "import"
/** The built-in character sets: they can't name anything either. */
const CLASS_NAMES = new Set(["digit", "upper", "lower", "alpha", "alnum"])
const EXAMPLE_END = new Set(["type", "fn", "pattern", "chars", IMPORT, "where", "by", "ok", "bad"])
/**
 * The nesting depth at which parsing stops with `rule-too-large` (draft: "a binding may stop parsing beyond a
 * nesting depth it documents, at least 2000"). A guard for the stack only: the nesting limit (128) is a size check,
 * after inlining (compile.ts). The parser and the passes after it nest on an explicit stack (`run`), so their use
 * of the JavaScript stack doesn't grow with the nesting.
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
  /** A name being defined or bound: not a word of the language, `import`, a built-in character set or `_`. */
  const fresh = () =>
    isWord() || is("_") || is(IMPORT) || (peek().t === "id" && CLASS_NAMES.has(peek().v))
      ? fail("a word of the rule language, import, a built-in character set or _ can't be a name")
      : ident()
  /** The names of the file's character sets, patterns and functions: one namespace, so no capture or parameter takes one. */
  const defined = new Set(ts.flatMap((t, k) => (t.t === "id" && TOP.has(t.v) && t.v !== "type" && ts[k + 1]?.t === "id" ? [ts[k + 1]!.v] : [])))
  /** A capture's or a parameter's name: as `fresh`, and not a character set, pattern or function of the file. */
  const bound = () => (peek().t === "id" && defined.has(peek().v) ? fail("a character set, pattern or function name can't name a capture or a parameter") : fresh())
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
  /** One level of nesting: groups, captures, parentheses, call arguments, `not`, unary `-`, `if` (draft v3, Limits). */
  const enter = (): void => {
    if (++depth > MAX_NESTING) throw new RuleError("rule-too-large", `nesting deeper than ${MAX_NESTING}`)
  }
  const leave = <T>(v: T): T => (depth--, v)
  const nested = <T>(f: () => T): T => (enter(), leave(f()))

  // ── patterns ──
  // Tasks on an explicit stack (`run`): a pattern nests on the heap, not on the JavaScript stack. Alternatives,
  // sequences and counts are loops.
  function* patternT(): Task<PatAst> {
    const alts: PatAst[] = []
    for (;;) {
      const items: PatAst[] = []
      do items.push(postfix(yield* sub(pprimT())))
      while (startsPrim())
      alts.push(items.length === 1 ? items[0]! : { k: "seq", items })
      if (!is("|")) return alts.length === 1 ? alts[0]! : { k: "alt", items: alts }
      i++
    }
  }
  /** A character set or named pattern (`pname ::= [a-z_] …`): not `_`, a word, or `import`, so a pattern ends at an import; an uppercase word (a tag) is no pname. */
  const isPname = () => peek().t === "id" && /^[a-z_]/.test(peek().v) && !isWord() && !is("_") && !is(IMPORT)
  const startsPrim = () => peek().t === "str" || is("(") || is("{") || isPname()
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
  function* pprimT(): Task<PatAst> {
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
      const p = leave(yield* sub(patternT()))
      eat(")")
      return { ...p, group: (p.group ?? 0) + 1 }
    }
    if (is("{")) {
      i++
      enter()
      const name = bound()
      eat(":")
      const p = yield* sub(patternT())
      const range = is("in") ? [(i++, yield* sub(operandT(SUM))), (eat(".."), yield* sub(operandT(SUM)))] as const : undefined
      eat("}")
      return leave({ k: "cap", name, p, range })
    }
    if (!startsPrim()) fail("expected a pattern")
    return { k: "ref", name: ident() }
  }

  // ── expressions ──
  // Precedence climbing over the grammar's levels, loosest first: `or` chains of `and` chains of `not` or a
  // comparison, a comparison of sums, sums of terms, terms of unary operands. Each level's operators are a loop;
  // nesting is a task on the explicit stack.
  function* exprT(): Task<Expr> {
    return is("if") ? yield* sub(ifT()) : yield* sub(operandT(OR))
  }
  function* ifT(): Task<Expr> {
    i++
    enter()
    const c = yield* sub(exprT())
    eat("then")
    const t = yield* sub(exprT())
    eat("else")
    return leave({ k: "if", c, t, e: yield* sub(exprT()) })
  }
  /** An expression of level `min`: a `not` where the level allows one, or a unary operand, and the operators after it. */
  function* operandT(min: Level): Task<Expr> {
    if (min <= NOT && is("not")) {
      i++
      enter()
      const a = leave(yield* sub(operandT(NOT)))
      return yield* sub(climbT({ k: "not", a }, AND, min))
    }
    return yield* sub(climbT(yield* sub(unaryT()), TERM, min))
  }
  /** The operators after `first`, an operand of level `from`, through level `min`: each level a flat chain, a comparison one operator. */
  function* climbT(first: Expr, from: Level, min: Level): Task<Expr> {
    const at = (level: Level) => from >= level && min <= level
    const t = at(TERM) ? yield* sub(chainT(first, ["*", "div", "mod"], unaryT)) : first
    const s = at(SUM) ? yield* sub(chainT(t, ["+", "-"], () => operandT(TERM))) : t
    const c = at(NOT) ? yield* sub(comparisonT(s)) : s
    const a = at(AND) ? yield* sub(chainT(c, ["and"], () => operandT(NOT))) : c
    return min <= OR ? yield* sub(chainT(a, ["or"], () => operandT(AND))) : a
  }
  /** One precedence level: its operands and operators in a flat chain (a single operand stands alone). */
  function* chainT(first: Expr, ops: readonly string[], next: () => Task<Expr>): Task<Expr> {
    const xs = [first]
    const found: string[] = []
    while (ops.some((o) => is(o))) {
      found.push(ts[i++]!.v)
      xs.push(yield* sub(next()))
    }
    return found.length === 0 ? first : { k: "chain", xs, ops: found }
  }
  function* comparisonT(a: Expr): Task<Expr> {
    if (["==", "!=", "<", "<=", ">", ">="].some((o) => is(o))) {
      const op = ts[i++]!.v
      return { k: "bin", op, a, b: yield* sub(operandT(SUM)) }
    }
    if (!is("in")) return a
    i++
    if (is("{")) {
      i++
      const set = [yield* sub(unaryT())]
      while (is(",")) {
        i++
        set.push(yield* sub(unaryT()))
      }
      eat("}")
      return { k: "ins", a, set }
    }
    const lo = yield* sub(operandT(SUM))
    eat("..")
    return { k: "inr", a, lo, hi: yield* sub(operandT(SUM)) }
  }
  function* unaryT(): Task<Expr> {
    const tk = peek()
    if (is("-")) {
      i++
      enter()
      return { k: "neg", a: leave(yield* sub(unaryT())) }
    }
    if (tk.t === "num") return { k: "num", v: BigInt(number()) }
    if (tk.t === "str") return i++, { k: "str", v: tk.v }
    if (is("(")) {
      i++
      enter()
      const e = leave(yield* sub(exprT()))
      eat(")")
      return { ...e, paren: (e.paren ?? 0) + 1 }
    }
    // `has` and `len` stand only as calls; any other word of the language or built-in character set is no name here either.
    const builtin = (is("has") || is("len")) && is("(", 1)
    const name = builtin ? ident() : fresh()
    if (is("(")) {
      i++
      if (is(")")) return i++, { k: "call", name, args: [] }
      enter()
      const args = [yield* sub(exprT())]
      while (is(",")) {
        i++
        args.push(yield* sub(exprT()))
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
  const expr = (): Expr => run(exprT())
  const pattern = (): PatAst => run(patternT())
  const list = <T>(item: () => T, close: string): T[] => {
    const xs = [item()]
    while (is(",")) { i++; xs.push(item()) }
    eat(close)
    return xs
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
      if (peek().t === "end" || (peek().t === "id" && (TOP.has(peek().v) || is(IMPORT) || is("ok") || is("bad") || is("where")))) break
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
    if (peek().t !== "str") return isPname() ? { k: "ref", name: ident() } : fail("expected a character, a range or a character set")
    const lo = string()
    if (!is("..") || !touching()) return { k: "char", s: lo }
    i++
    if (peek().t !== "str" || !touching()) fail('a range is written "a".."f", without blanks')
    return { k: "range", lo, hi: string() }
  }

  const item = (): Item => {
    const kw = ident()
    if (kw === "chars") {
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
    if (kw !== "type") return fail(`expected chars, fn, pattern, type or import`)
    const name = peek().t === "id" && /^[A-Z][A-Za-z0-9_]*$/.test(peek().v) ? ts[i++]!.v : fail("expected a type name")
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
  /** A type name of the core grammar. */
  const typeName = () => (peek().t === "id" && /^[A-Z][A-Za-z0-9_]*$/.test(peek().v) ? ts[i++]!.v : fail("expected a type name"))
  /**
   * `import module ( Name, … [,] )`, read and dropped: the rule language reads no other file, and its definitions are
   * local to their file. The module is one token, up to a blank or `(`.
   */
  const importDecl = (): void => {
    i++
    if (is("(") || peek().t === "end") fail("expected a module")
    do i++
    while (touching() && !is("(") && peek().t !== "end")
    eat("(")
    typeName()
    while (is(",")) {
      i++
      if (is(")")) break
      typeName()
    }
    eat(")")
  }
  const items: Item[] = []
  while (peek().t !== "end") {
    if (is(IMPORT)) importDecl()
    else items.push(item())
  }
  return items
}
