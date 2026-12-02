/**
 * Rule-language spike: the parser. Reads `fn`, `pattern … [where …]` and
 * `type NAME = <shape> [by "…"] where Tag(args): conds… [ok …] [bad …]`;
 * the shape and the examples are skipped.
 */

export class RuleError extends Error {
  constructor(readonly code: "schema-syntax" | "rule-invalid" | "rule-too-large", message: string) {
    super(message)
  }
}

export type PatAst =
  | { readonly k: "str"; readonly text: string }
  | { readonly k: "range"; readonly lo: string; readonly hi: string }
  | { readonly k: "ref"; readonly name: string }
  | { readonly k: "seq" | "alt"; readonly items: readonly PatAst[] }
  | { readonly k: "opt"; readonly p: PatAst }
  | { readonly k: "rep"; readonly p: PatAst; readonly min: number; readonly max: number | undefined }
  | { readonly k: "cap"; readonly name: string; readonly p: PatAst; readonly range: readonly [Expr, Expr] | undefined }

export type Expr =
  | { readonly k: "num"; readonly v: bigint }
  | { readonly k: "str"; readonly v: string }
  | { readonly k: "var"; readonly name: string }
  | { readonly k: "call"; readonly name: string; readonly args: readonly Expr[] }
  | { readonly k: "dflt"; readonly name: string; readonly v: Expr }
  | { readonly k: "bin"; readonly op: string; readonly a: Expr; readonly b: Expr }
  | { readonly k: "not" | "neg"; readonly a: Expr }
  | { readonly k: "if"; readonly c: Expr; readonly t: Expr; readonly e: Expr }
  | { readonly k: "inr"; readonly a: Expr; readonly lo: Expr; readonly hi: Expr }
  | { readonly k: "ins"; readonly a: Expr; readonly set: readonly Expr[] }
  | { readonly k: "is"; readonly name: string; readonly p: PatAst }

export interface Cond { readonly e: Expr; readonly msg: string | undefined; readonly src: string }
export interface Clause { readonly tag: string; readonly args: readonly string[]; readonly conds: readonly Cond[] }
export type Item =
  | { readonly k: "fn"; readonly name: string; readonly params: readonly string[]; readonly body: Expr }
  | { readonly k: "pattern"; readonly name: string; readonly p: PatAst; readonly conds: readonly Cond[] }
  | { readonly k: "type"; readonly name: string; readonly clauses: readonly Clause[] }

interface Token { readonly t: "id" | "num" | "str" | "op" | "end"; readonly v: string; readonly at: number }

const OPS = ["..", "??", "==", "!=", "<=", ">=", "(", ")", "{", "}", "[", "]", "<", ">", ",", ":", "|", "?", "*", "=", "+", "-", "."]
const ESCAPES: Record<string, string> = { '"': '"', "\\": "\\", n: "\n", r: "\r", t: "\t" }

function lex(src: string): Token[] {
  const out: Token[] = []
  const fail = (at: number, what: string): never => {
    throw new RuleError("schema-syntax", `line ${src.slice(0, at).split("\n").length}: ${what}`)
  }
  let i = 0
  while (i < src.length) {
    const c = src[i]!
    if (/\s/.test(c)) i++
    else if (src.startsWith("//", i)) while (i < src.length && src[i] !== "\n") i++
    else if (/[A-Za-z_]/.test(c)) {
      const m = /^[A-Za-z_][A-Za-z0-9_]*/.exec(src.slice(i, i + 256))![0]
      out.push({ t: "id", v: m, at: i })
      i += m.length
    } else if (/[0-9]/.test(c)) {
      const m = /^[0-9]+/.exec(src.slice(i, i + 64))![0]
      out.push({ t: "num", v: m, at: i })
      i += m.length
    } else if (c === '"') {
      const at = i++
      let v = ""
      while (src[i] !== '"') {
        if (i >= src.length || src[i] === "\n") fail(at, "unterminated string")
        if (src[i] !== "\\") v += src[i++]
        else if (src[i + 1] === "u") {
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
      out.push({ t: "str", v, at })
    } else {
      const op = OPS.find((o) => src.startsWith(o, i)) ?? fail(i, `unexpected ${JSON.stringify(c)}`)
      out.push({ t: "op", v: op, at: i })
      i += op.length
    }
  }
  out.push({ t: "end", v: "", at: src.length })
  return out
}

/** Words that end a pattern or a condition list; they can't name a pattern. */
const STOP = new Set(["type", "fn", "pattern", "import", "where", "otherwise", "in", "by", "ok", "bad"])
const TOP = new Set(["type", "fn", "pattern", "import"])
const MAX_NESTING = 128

export function parse(src: string): Item[] {
  const ts = lex(src)
  let i = 0
  let depth = 0
  const peek = (k = 0) => ts[i + k]!
  const is = (v: string, k = 0) => peek(k).v === v && peek(k).t !== "str"
  const fail = (what: string): never => {
    throw new RuleError("schema-syntax", `line ${src.slice(0, peek().at).split("\n").length}: ${what}, found ${JSON.stringify(peek().v) || "the end"}`)
  }
  const eat = (v: string) => (is(v) ? ts[i++]! : fail(`expected ${v}`))
  const ident = () => (peek().t === "id" ? ts[i++]!.v : fail("expected a name"))
  const string = () => (peek().t === "str" ? ts[i++]!.v : fail("expected a string"))
  const nat = () => (peek().t === "num" ? Number(ts[i++]!.v) : fail("expected a number"))
  const nested = <T>(f: () => T): T => {
    if (++depth > MAX_NESTING) throw new RuleError("rule-too-large", `nesting deeper than ${MAX_NESTING}`)
    const v = f()
    depth--
    return v
  }
  const list = <T>(item: () => T, close: string): T[] => {
    const xs = [item()]
    while (is(",")) { i++; xs.push(item()) }
    eat(close)
    return xs
  }

  // ── patterns ──
  const pattern = (): PatAst => nested(() => {
    const items = [pseq()]
    while (is("|")) { i++; items.push(pseq()) }
    return items.length === 1 ? items[0]! : { k: "alt", items }
  })
  const startsPrim = () => peek().t === "str" || is("(") || is("{") || (peek().t === "id" && !STOP.has(peek().v))
  const pseq = (): PatAst => {
    const items = [prep()]
    while (startsPrim()) items.push(prep())
    return items.length === 1 ? items[0]! : { k: "seq", items }
  }
  const prep = (): PatAst => {
    const p = pprim()
    if (is("?")) return i++, { k: "opt", p }
    if (!is("*")) return p
    i++
    if (peek().t !== "num") return { k: "rep", p, min: 0, max: undefined }
    const min = nat()
    if (!is("..")) return { k: "rep", p, min, max: min }
    i++
    return { k: "rep", p, min, max: peek().t === "num" ? nat() : undefined }
  }
  const pprim = (): PatAst => {
    if (peek().t === "str") {
      const lo = string()
      if (!is("..")) return { k: "str", text: lo }
      i++
      return { k: "range", lo, hi: string() }
    }
    if (is("(")) {
      i++
      const p = pattern()
      eat(")")
      return p
    }
    if (is("{")) {
      i++
      const name = ident()
      eat(":")
      const p = pattern()
      const range = is("in") ? (i++, [sum(), (eat(".."), sum())] as const) : undefined
      eat("}")
      return { k: "cap", name, p, range }
    }
    if (!startsPrim()) fail("expected a pattern")
    return { k: "ref", name: ident() }
  }

  // ── expressions ──
  const expr = (): Expr => nested(() => {
    if (!is("if")) return disj()
    i++
    const c = expr()
    eat("then")
    const t = expr()
    eat("else")
    return { k: "if", c, t, e: expr() }
  })
  const binary = (ops: readonly string[], next: () => Expr) => (): Expr => {
    let a = next()
    while (ops.some((o) => is(o))) {
      const op = ts[i++]!.v
      a = { k: "bin", op, a, b: next() }
    }
    return a
  }
  const neg = (): Expr => (is("not") ? (i++, { k: "not", a: nested(neg) }) : cmp())
  const cmp = (): Expr => {
    const a = sum()
    if (["==", "!=", "<", "<=", ">", ">="].some((o) => is(o))) return { k: "bin", op: ts[i++]!.v, a, b: sum() }
    if (!is("in")) return a
    i++
    if (is("{")) return i++, { k: "ins", a, set: list(unary, "}") }
    const lo = sum()
    eat("..")
    return { k: "inr", a, lo, hi: sum() }
  }
  const unary = (): Expr => {
    const tk = peek()
    if (is("-")) return i++, { k: "neg", a: nested(unary) }
    if (tk.t === "num") return i++, { k: "num", v: BigInt(tk.v) }
    if (tk.t === "str") return i++, { k: "str", v: tk.v }
    if (is("(")) {
      i++
      const e = expr()
      eat(")")
      return e
    }
    const name = ident()
    if (is("(")) return i++, { k: "call", name, args: list(expr, ")") }
    if (is("??")) return i++, { k: "dflt", name, v: unary() }
    return { k: "var", name }
  }
  const term = binary(["*", "div", "mod"], unary)
  const sum = binary(["+", "-"], term)
  const conj = binary(["and"], neg)
  const disj = binary(["or"], conj)

  // ── conditions and items ──
  const cond = (): Cond => {
    const from = peek().at
    const isCond = peek().t === "id" && is("is", 1)
    const e: Expr = isCond ? { k: "is", name: ident(), p: (i++, pattern()) } : expr()
    const to = peek().at
    const msg = is("otherwise") ? (i++, string()) : undefined
    return { e, msg, src: src.slice(from, to).trim().replace(/\s+/g, " ") }
  }
  const conds = (): Cond[] => {
    const cs = [cond()]
    while (is(",")) {
      i++
      if (peek().t === "end" || TOP.has(peek().v) || is("ok") || is("bad") || is("where")) break
      cs.push(cond())
    }
    return cs
  }
  const skipExample = () => {
    i++
    do i++
    while (peek().t !== "end" && !(peek().t === "id" && STOP.has(peek().v) && peek().v !== "in"))
  }
  const item = (): Item => {
    const kw = ident()
    if (kw === "fn") {
      const name = ident()
      eat("(")
      const params = is(")") ? (i++, []) : list(ident, ")")
      eat("=")
      return { k: "fn", name, params, body: expr() }
    }
    if (kw === "pattern") {
      const name = ident()
      eat("=")
      const p = pattern()
      return { k: "pattern", name, p, conds: is("where") ? (i++, conds()) : [] }
    }
    if (kw !== "type") return fail(`expected fn, pattern or type`)
    const name = ident()
    while (peek().t !== "end" && !(peek().t === "id" && STOP.has(peek().v) && peek().v !== "in")) i++ // the shape, read loosely
    const clauses: Clause[] = []
    for (;;) {
      if (is("by")) { i++; string() }
      else if (is("ok") || is("bad")) skipExample()
      else if (is("where")) {
        i++
        const tag = ident()
        eat("(")
        const args = list(() => (is("_") ? (i++, "_") : ident()), ")")
        eat(":")
        clauses.push({ tag, args, conds: conds() })
      } else break
    }
    return { k: "type", name, clauses }
  }
  const items: Item[] = []
  while (peek().t !== "end") items.push(item())
  return items
}
